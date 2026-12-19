cuda_tile.module @m {
  entry @rmsnorm_bwd_part_bf16_d257(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<f32>>, %arg3: tile<f32>, %arg4: tile<ptr<bf16>>, %arg5: tile<ptr<f32>>) {
    %0 = make_token : token
    %1, %2, %3 = get_tile_block_id : tile<i32>
    %4 = constant <i32: 4> : tile<i32>
    %5 = muli %1, %4 : tile<i32>
    %6 = constant <i32: 1> : tile<i32>
    %7 = mini %1, %6 signed : tile<i32>
    %8 = addi %5, %7 : tile<i32>
    %9 = constant <i32: 1> : tile<i32>
    %10 = cmpi less_than %1, %9, signed : tile<i32> -> tile<i1>
    %11 = constant <i32: 1> : tile<i32>
    %12 = constant <i32: 0> : tile<i32>
    %13 = select %10, %11, %12 : tile<i1>, tile<i32>
    %14 = constant <i32: 4> : tile<i32>
    %15 = addi %14, %13 : tile<i32>
    %16 = addi %8, %15 : tile<i32>
    %17 = constant <i32: 0> : tile<i32>
    %18 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %19 = offset %18, %17 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %20 = make_tensor_view %19, shape = [65, 257], strides = [257, 1] : tensor_view<65x257xbf16, strides=[257, 1]>
    %21 = make_partition_view %20 : partition_view<tile=(1x512), padding_value = zero, tensor_view<65x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %22 = constant <i32: 0> : tile<i32>
    %23 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %24 = offset %23, %22 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %25 = make_tensor_view %24, shape = [65, 257], strides = [257, 1] : tensor_view<65x257xbf16, strides=[257, 1]>
    %26 = make_partition_view %25 : partition_view<tile=(1x512), padding_value = zero, tensor_view<65x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %27 = constant <i32: 0> : tile<i32>
    %28 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %29 = offset %28, %27 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %30 = make_tensor_view %29, shape = [65, 257], strides = [257, 1] : tensor_view<65x257xbf16, strides=[257, 1]>
    %31 = make_partition_view %30 : partition_view<tile=(1x512), tensor_view<65x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %32 = constant <i32: 0> : tile<i32>
    %33 = assume div_by<16>, %arg5 : tile<ptr<f32>>
    %34 = offset %33, %32 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %35 = make_tensor_view %34, shape = [16, 257], strides = [257, 1] : tensor_view<16x257xf32, strides=[257, 1]>
    %36 = make_partition_view %35 : partition_view<tile=(1x512), padding_value = zero, tensor_view<16x257xf32, strides=[257, 1]>, dim_map=[0, 1]>
    %37 = make_partition_view %35 : partition_view<tile=(1x512), tensor_view<16x257xf32, strides=[257, 1]>, dim_map=[0, 1]>
    %38 = constant <i32: 0> : tile<i32>
    %39 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %40 = make_tensor_view %39, shape = [1, 257], strides = [257, 1] : tensor_view<1x257xf32, strides=[257, 1]>
    %41 = make_partition_view %40 : partition_view<tile=(1x512), padding_value = zero, tensor_view<1x257xf32, strides=[257, 1]>, dim_map=[0, 1]>
    %42, %43 = load_view_tko weak %41[%38, %38] token=%0 : partition_view<tile=(1x512), padding_value = zero, tensor_view<1x257xf32, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x512xf32>, token
    %44 = constant <f32: 0.0> : tile<1x512xf32>
    %45 = constant <i32: 1> : tile<i32>
    %46, %47 = for %48 in (%8 to %16, step %45) : tile<i32> iter_values(%49 = %44, %50 = %0) -> (tile<1x512xf32>, token) {
      %51, %52 = load_view_tko weak %26[%48, %38] token=%0 : partition_view<tile=(1x512), padding_value = zero, tensor_view<65x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x512xbf16>, token
      %53 = ftof %51 rounding<nearest_even> : tile<1x512xbf16> -> tile<1x512xf32>
      %54, %55 = load_view_tko weak %21[%48, %38] token=%0 : partition_view<tile=(1x512), padding_value = zero, tensor_view<65x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x512xbf16>, token
      %56 = ftof %54 rounding<nearest_even> : tile<1x512xbf16> -> tile<1x512xf32>
      %57 = mulf %53, %53 rounding<nearest_even> : tile<1x512xf32>
      %58 = reshape %57 : tile<1x512xf32> -> tile<512xf32>
      %59 = reduce %58 dim=0 identities=[0.0 : f32] : tile<512xf32> -> tile<f32> (%60: tile<f32>, %61: tile<f32>) {
        %62 = addf %60, %61 rounding<nearest_even> : tile<f32>
        yield %62 : tile<f32>
      }
      %63 = constant <f32: 257.0> : tile<f32>
      %64 = divf %59, %63 rounding<nearest_even> : tile<f32>
      %65 = addf %64, %arg3 rounding<nearest_even> : tile<f32>
      %66 = sqrt %65 rounding<nearest_even> : tile<f32>
      %67 = constant <f32: 1.0> : tile<f32>
      %68 = divf %67, %66 rounding<nearest_even> : tile<f32>
      %69 = mulf %56, %42 rounding<nearest_even> : tile<1x512xf32>
      %70 = mulf %69, %53 rounding<nearest_even> : tile<1x512xf32>
      %71 = reshape %70 : tile<1x512xf32> -> tile<512xf32>
      %72 = reduce %71 dim=0 identities=[0.0 : f32] : tile<512xf32> -> tile<f32> (%73: tile<f32>, %74: tile<f32>) {
        %75 = addf %73, %74 rounding<nearest_even> : tile<f32>
        yield %75 : tile<f32>
      }
      %76 = constant <f32: 257.0> : tile<f32>
      %77 = divf %72, %76 rounding<nearest_even> : tile<f32>
      %78 = mulf %68, %68 rounding<nearest_even> : tile<f32>
      %79 = mulf %77, %78 rounding<nearest_even> : tile<f32>
      %80 = reshape %79 : tile<f32> -> tile<1x1xf32>
      %81 = broadcast %80 : tile<1x1xf32> -> tile<1x512xf32>
      %82 = mulf %53, %81 rounding<nearest_even> : tile<1x512xf32>
      %83 = subf %69, %82 rounding<nearest_even> : tile<1x512xf32>
      %84 = reshape %68 : tile<f32> -> tile<1x1xf32>
      %85 = broadcast %84 : tile<1x1xf32> -> tile<1x512xf32>
      %86 = mulf %83, %85 rounding<nearest_even> : tile<1x512xf32>
      %87 = ftof %86 rounding<nearest_even> : tile<1x512xf32> -> tile<1x512xbf16>
      %88 = store_view_tko weak %87, %31[%48, %38] token=%50 : tile<1x512xbf16>, partition_view<tile=(1x512), tensor_view<65x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      %89 = mulf %56, %53 rounding<nearest_even> : tile<1x512xf32>
      %90 = mulf %89, %85 rounding<nearest_even> : tile<1x512xf32>
      %91 = addf %49, %90 rounding<nearest_even> : tile<1x512xf32>
      continue %91, %88 : tile<1x512xf32>, token
    }
    %92 = store_view_tko weak %46, %37[%1, %38] token=%47 : tile<1x512xf32>, partition_view<tile=(1x512), tensor_view<16x257xf32, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
