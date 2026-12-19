cuda_tile.module @m {
  entry @rmsnorm_bwd_part_bf16_d4096(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<f32>>, %arg3: tile<f32>, %arg4: tile<ptr<f32>>, %arg5: tile<ptr<f32>>) {
    %0 = make_token : token
    %1, %2, %3 = get_tile_block_id : tile<i32>
    %4 = constant <i32: 4> : tile<i32>
    %5 = muli %1, %4 : tile<i32>
    %6 = constant <i32: 0> : tile<i32>
    %7 = mini %1, %6 signed : tile<i32>
    %8 = addi %5, %7 : tile<i32>
    %9 = constant <i32: 0> : tile<i32>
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
    %20 = make_tensor_view %19, shape = [128, 4096], strides = [4096, 1] : tensor_view<128x4096xbf16, strides=[4096, 1]>
    %21 = make_partition_view %20 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<128x4096xbf16, strides=[4096, 1]>, dim_map=[0, 1]>
    %22 = constant <i32: 0> : tile<i32>
    %23 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %24 = offset %23, %22 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %25 = make_tensor_view %24, shape = [128, 4096], strides = [4096, 1] : tensor_view<128x4096xbf16, strides=[4096, 1]>
    %26 = make_partition_view %25 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<128x4096xbf16, strides=[4096, 1]>, dim_map=[0, 1]>
    %27 = constant <i32: 0> : tile<i32>
    %28 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %29 = offset %28, %27 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %30 = make_tensor_view %29, shape = [128, 4096], strides = [4096, 1] : tensor_view<128x4096xf32, strides=[4096, 1]>
    %31 = make_partition_view %30 : partition_view<tile=(1x1024), tensor_view<128x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>
    %32 = constant <i32: 0> : tile<i32>
    %33 = assume div_by<16>, %arg5 : tile<ptr<f32>>
    %34 = offset %33, %32 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %35 = make_tensor_view %34, shape = [32, 4096], strides = [4096, 1] : tensor_view<32x4096xf32, strides=[4096, 1]>
    %36 = make_partition_view %35 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<32x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>
    %37 = make_partition_view %35 : partition_view<tile=(1x1024), tensor_view<32x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>
    %38 = constant <i32: 0> : tile<i32>
    %39 = constant <f32: 0.0> : tile<1x1024xf32>
    %40 = constant <i32: 0> : tile<i32>
    %41 = constant <i32: 4> : tile<i32>
    %42 = constant <i32: 1> : tile<i32>
    %43 = for %44 in (%40 to %41, step %42) : tile<i32> iter_values(%45 = %0) -> (token) {
      %46 = store_view_tko weak %39, %37[%1, %44] token=%45 : tile<1x1024xf32>, partition_view<tile=(1x1024), tensor_view<32x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      continue %46 : token
    }
    %47 = constant <i32: 1> : tile<i32>
    %48 = for %49 in (%8 to %16, step %47) : tile<i32> iter_values(%50 = %43) -> (token) {
      %51 = constant <i32: 0> : tile<i32>
      %52 = constant <i32: 4> : tile<i32>
      %53 = constant <i32: 1> : tile<i32>
      %54 = constant <f32: 0.0> : tile<f32>
      %55 = constant <f32: 0.0> : tile<f32>
      %56, %57 = for %58 in (%51 to %52, step %53) : tile<i32> iter_values(%59 = %54, %60 = %55) -> (tile<f32>, tile<f32>) {
        %61, %62 = load_view_tko weak %26[%49, %58] token=%0 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<128x4096xbf16, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xbf16>, token
        %63 = ftof %61 rounding<nearest_even> : tile<1x1024xbf16> -> tile<1x1024xf32>
        %64, %65 = load_view_tko weak %21[%49, %58] token=%0 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<128x4096xbf16, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xbf16>, token
        %66 = ftof %64 rounding<nearest_even> : tile<1x1024xbf16> -> tile<1x1024xf32>
        %67 = assume div_by<16>, %arg2 : tile<ptr<f32>>
        %68 = make_tensor_view %67, shape = [1, 4096], strides = [4096, 1] : tensor_view<1x4096xf32, strides=[4096, 1]>
        %69 = make_partition_view %68 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<1x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>
        %70, %71 = load_view_tko weak %69[%38, %58] token=%0 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<1x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xf32>, token
        %72 = mulf %63, %63 rounding<nearest_even> : tile<1x1024xf32>
        %73 = reshape %72 : tile<1x1024xf32> -> tile<1024xf32>
        %74 = reduce %73 dim=0 identities=[0.0 : f32] : tile<1024xf32> -> tile<f32> (%75: tile<f32>, %76: tile<f32>) {
          %77 = addf %75, %76 rounding<nearest_even> : tile<f32>
          yield %77 : tile<f32>
        }
        %78 = addf %59, %74 rounding<nearest_even> : tile<f32>
        %79 = mulf %66, %70 rounding<nearest_even> : tile<1x1024xf32>
        %80 = mulf %79, %63 rounding<nearest_even> : tile<1x1024xf32>
        %81 = reshape %80 : tile<1x1024xf32> -> tile<1024xf32>
        %82 = reduce %81 dim=0 identities=[0.0 : f32] : tile<1024xf32> -> tile<f32> (%83: tile<f32>, %84: tile<f32>) {
          %85 = addf %83, %84 rounding<nearest_even> : tile<f32>
          yield %85 : tile<f32>
        }
        %86 = addf %60, %82 rounding<nearest_even> : tile<f32>
        continue %78, %86 : tile<f32>, tile<f32>
      }
      %87 = constant <f32: 4096.0> : tile<f32>
      %88 = divf %56, %87 rounding<nearest_even> : tile<f32>
      %89 = addf %88, %arg3 rounding<nearest_even> : tile<f32>
      %90 = sqrt %89 rounding<nearest_even> : tile<f32>
      %91 = constant <f32: 1.0> : tile<f32>
      %92 = divf %91, %90 rounding<nearest_even> : tile<f32>
      %93 = constant <f32: 4096.0> : tile<f32>
      %94 = divf %57, %93 rounding<nearest_even> : tile<f32>
      %95 = mulf %92, %92 rounding<nearest_even> : tile<f32>
      %96 = mulf %94, %95 rounding<nearest_even> : tile<f32>
      %97 = constant <i32: 0> : tile<i32>
      %98 = constant <i32: 4> : tile<i32>
      %99 = constant <i32: 1> : tile<i32>
      %100 = for %101 in (%97 to %98, step %99) : tile<i32> iter_values(%102 = %50) -> (token) {
        %103, %104 = load_view_tko weak %26[%49, %101] token=%0 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<128x4096xbf16, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xbf16>, token
        %105 = ftof %103 rounding<nearest_even> : tile<1x1024xbf16> -> tile<1x1024xf32>
        %106, %107 = load_view_tko weak %21[%49, %101] token=%0 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<128x4096xbf16, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xbf16>, token
        %108 = ftof %106 rounding<nearest_even> : tile<1x1024xbf16> -> tile<1x1024xf32>
        %109 = assume div_by<16>, %arg2 : tile<ptr<f32>>
        %110 = make_tensor_view %109, shape = [1, 4096], strides = [4096, 1] : tensor_view<1x4096xf32, strides=[4096, 1]>
        %111 = make_partition_view %110 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<1x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>
        %112, %113 = load_view_tko weak %111[%38, %101] token=%0 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<1x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xf32>, token
        %114 = mulf %108, %112 rounding<nearest_even> : tile<1x1024xf32>
        %115 = reshape %96 : tile<f32> -> tile<1x1xf32>
        %116 = broadcast %115 : tile<1x1xf32> -> tile<1x1024xf32>
        %117 = mulf %105, %116 rounding<nearest_even> : tile<1x1024xf32>
        %118 = subf %114, %117 rounding<nearest_even> : tile<1x1024xf32>
        %119 = reshape %92 : tile<f32> -> tile<1x1xf32>
        %120 = broadcast %119 : tile<1x1xf32> -> tile<1x1024xf32>
        %121 = mulf %118, %120 rounding<nearest_even> : tile<1x1024xf32>
        %122 = store_view_tko weak %121, %31[%49, %101] token=%102 : tile<1x1024xf32>, partition_view<tile=(1x1024), tensor_view<128x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> token
        %123, %124 = load_view_tko weak %36[%1, %101] token=%122 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<32x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xf32>, token
        %125 = mulf %108, %105 rounding<nearest_even> : tile<1x1024xf32>
        %126 = mulf %125, %120 rounding<nearest_even> : tile<1x1024xf32>
        %127 = addf %123, %126 rounding<nearest_even> : tile<1x1024xf32>
        %128 = store_view_tko weak %127, %37[%1, %101] token=%124 : tile<1x1024xf32>, partition_view<tile=(1x1024), tensor_view<32x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> token
        continue %128 : token
      }
      continue %100 : token
    }
    return
  }
}
