cuda_tile.module @m {
  entry @ce_smooth_bwd_bf16_v50257(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<i32>, %arg5: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg1 : tile<ptr<i32>>
    %2 = make_tensor_view %1, shape = [17], strides = [1] : tensor_view<17xi32, strides=[1]>
    %3 = make_partition_view %2 : partition_view<tile=(1), padding_value = zero, tensor_view<17xi32, strides=[1]>, dim_map=[0]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8 = load_view_tko weak %3[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<17xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %9 = reshape %7 : tile<1xi32> -> tile<i32>
    %10 = cmpi equal %9, %arg4, signed : tile<i32> -> tile<i1>
    %11 = if %10 -> (token) {
      %12 = constant <f32: 0.0> : tile<1x1024xf32>
      %13 = ftof %12 rounding<nearest_even> : tile<1x1024xf32> -> tile<1x1024xbf16>
      %14 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
      %15 = make_tensor_view %14, shape = [17, 50257], strides = [50257, 1] : tensor_view<17x50257xbf16, strides=[50257, 1]>
      %16 = make_partition_view %15 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xbf16, strides=[50257, 1]>, dim_map=[0, 1]>
      %17, %18, %19 = get_tile_block_id : tile<i32>
      %20 = store_view_tko weak %13, %16[%4, %18] token=%0 : tile<1x1024xbf16>, partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xbf16, strides=[50257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      yield %20 : token
    } else {
      %21 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
      %22 = make_tensor_view %21, shape = [17, 50257], strides = [50257, 1] : tensor_view<17x50257xbf16, strides=[50257, 1]>
      %23 = make_partition_view %22 : partition_view<tile=(1x1024), padding_value = neg_inf, tensor_view<17x50257xbf16, strides=[50257, 1]>, dim_map=[0, 1]>
      %24, %25, %26 = get_tile_block_id : tile<i32>
      %27, %28 = load_view_tko weak %23[%4, %25] token=%0 : partition_view<tile=(1x1024), padding_value = neg_inf, tensor_view<17x50257xbf16, strides=[50257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xbf16>, token
      %29 = ftof %27 rounding<nearest_even> : tile<1x1024xbf16> -> tile<1x1024xf32>
      %30 = assume div_by<16>, %arg2 : tile<ptr<f32>>
      %31 = make_tensor_view %30, shape = [17], strides = [1] : tensor_view<17xf32, strides=[1]>
      %32 = make_partition_view %31 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>
      %33, %34 = load_view_tko weak %32[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xf32>, token
      %35 = reshape %33 : tile<1xf32> -> tile<f32>
      %36 = assume div_by<16>, %arg3 : tile<ptr<f32>>
      %37 = make_tensor_view %36, shape = [17], strides = [1] : tensor_view<17xf32, strides=[1]>
      %38 = make_partition_view %37 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>
      %39, %40 = load_view_tko weak %38[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xf32>, token
      %41 = reshape %39 : tile<1xf32> -> tile<f32>
      %42 = reshape %35 : tile<f32> -> tile<1x1xf32>
      %43 = broadcast %42 : tile<1x1xf32> -> tile<1x1024xf32>
      %44 = subf %29, %43 rounding<nearest_even> : tile<1x1024xf32>
      %45 = exp %44 : tile<1x1024xf32>
      %46, %47, %48 = get_tile_block_id : tile<i32>
      %49 = constant <i32: 1024> : tile<i32>
      %50 = muli %47, %49 : tile<i32>
      %51 = reshape %50 : tile<i32> -> tile<1x1xi32>
      %52 = broadcast %51 : tile<1x1xi32> -> tile<1x1024xi32>
      %53 = iota : tile<1xi32>
      %54 = reshape %53 : tile<1xi32> -> tile<1x1xi32>
      %55 = broadcast %54 : tile<1x1xi32> -> tile<1x1024xi32>
      %56 = constant <i32: 0> : tile<1x1024xi32>
      %57 = muli %55, %56 : tile<1x1024xi32>
      %58 = addi %52, %57 : tile<1x1024xi32>
      %59 = iota : tile<1024xi32>
      %60 = reshape %59 : tile<1024xi32> -> tile<1x1024xi32>
      %61 = addi %58, %60 : tile<1x1024xi32>
      %62 = reshape %9 : tile<i32> -> tile<1x1xi32>
      %63 = broadcast %62 : tile<1x1xi32> -> tile<1x1024xi32>
      %64 = cmpi equal %61, %63, signed : tile<1x1024xi32> -> tile<1x1024xi1>
      %65 = constant <i32: 50257> : tile<1x1024xi32>
      %66 = cmpi less_than %61, %65, signed : tile<1x1024xi32> -> tile<1x1024xi1>
      %67 = constant <i1: 0> : tile<1x1024xi1>
      %68 = select %64, %66, %67 : tile<1x1024xi1>, tile<1x1024xi1>
      %69 = constant <f32: 1.0> : tile<1x1024xf32>
      %70 = constant <f32: 0.0> : tile<1x1024xf32>
      %71 = select %68, %69, %70 : tile<1x1024xi1>, tile<1x1024xf32>
      %72 = constant <f32: 0.8999999761581421> : tile<1x1024xf32>
      %73 = mulf %72, %71 rounding<nearest_even> : tile<1x1024xf32>
      %74 = subf %45, %73 rounding<nearest_even> : tile<1x1024xf32>
      %75 = constant <f32: 1.9897724996553734E-6> : tile<1x1024xf32>
      %76 = subf %74, %75 rounding<nearest_even> : tile<1x1024xf32>
      %77 = reshape %41 : tile<f32> -> tile<1x1xf32>
      %78 = broadcast %77 : tile<1x1xf32> -> tile<1x1024xf32>
      %79 = mulf %76, %78 rounding<nearest_even> : tile<1x1024xf32>
      %80 = ftof %79 rounding<nearest_even> : tile<1x1024xf32> -> tile<1x1024xbf16>
      %81 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
      %82 = make_tensor_view %81, shape = [17, 50257], strides = [50257, 1] : tensor_view<17x50257xbf16, strides=[50257, 1]>
      %83 = make_partition_view %82 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xbf16, strides=[50257, 1]>, dim_map=[0, 1]>
      %84 = store_view_tko weak %80, %83[%4, %25] token=%0 : tile<1x1024xbf16>, partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xbf16, strides=[50257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      yield %84 : token
    }
    return
  }
}
